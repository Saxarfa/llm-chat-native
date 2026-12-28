import SwiftUI

/// Боковое меню, как в приложении Claude: логотип, сессии без значков, «Ещё»; внизу поверх списка — фото профиля
/// (настройки), поиск и «Новая сессия». Разделы — в нижней панели (`SectionBar`).
struct SidebarView: View {
    @Environment(AppModel.self) private var model
    let onClose: DrawerAction
    @State private var renaming: ChatSummary?
    @State private var deleting: ChatSummary?
    @State private var showSettings = false
    @State private var showPhone = false
    @State private var showSearch = false
    @AppStorage("drawer_folders") private var showFolders = false
    @State private var openFolders = Set(UserDefaults.standard.stringArray(forKey: SidebarView.openFoldersKey) ?? [])
    private static let openFoldersKey = "open_folders"

    /// Сколько недавних чатов видно в шторке; остальные — на экране «Недавние».
    private static let recentLimit = 8

    var body: some View {
        // Нижние кнопки стоят чуть ниже безопасной зоны, у полосы «домой», как у Claude.
        let resting: CGFloat = Screen.bottomInset > 0 ? -8 : 8
        // Замер снимков Claude 26.12.2026 (шторка 374 pt на экране 420): строки 17 pt с шагом 48 pt,
        // текст с 24 pt, справа поле 28 pt; плашка выбранной шире текста на 12 pt с обеих сторон.
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                if model.offline {
                    OfflineBanner(compact: true)
                        .padding(.bottom, 6)
                }
                chatList
                sectionTitle("Ещё")
                moreRow("Модели на телефоне", symbol: "iphone", busy: model.phone.hasActiveDownloads) { showPhone = true }
                    .accessibilityIdentifier("sidebar.phone")
                if !model.folders.isEmpty {
                    moreRow("Папки", symbol: "folder", open: showFolders) {
                        withAnimation(Theme.appear) { showFolders.toggle() }
                    }
                    .accessibilityIdentifier("sidebar.folders")
                    if showFolders {
                        ForEach(model.folders) { folder in
                            folderRow(folder)
                                .padding(.leading, 38)
                            if openFolders.contains(folder.id) {
                                ForEach(model.chats(in: folder)) { chat in
                                    row(chat).padding(.leading, 50)
                                }
                            }
                        }
                    }
                }
            }
            .padding(.horizontal, 12)
            .padding(.top, 4 + Theme.headerOverhang)
            // Без запаса последняя строка оставалась под нижними кнопками и не нажималась (UI-тест сборки 33).
            .padding(.bottom, 72)
            .background(SidebarScrollsToTop())
        }
        .refreshable { await model.refreshChats() }
        // Штатное размытие прокрутки без тонированного Material поверх списка.
        .softEdgeBar(edge: .top, tint: Theme.rail) {
            Wordmark(size: 27)
                .padding(.horizontal, 24)
                .frame(maxWidth: .infinity, alignment: .leading)
                .frame(height: Theme.headerButton)
        }
        .softEdgeBar(edge: .bottom, tint: Theme.rail) {
            footer
                .padding(.bottom, resting)
        }
        .background(Theme.rail.ignoresSafeArea())
        .chatActions(renaming: $renaming, deleting: $deleting)
        .alert("Не получилось", isPresented: noticeShown) {
            Button("Понятно", role: .cancel) { model.chatsNotice = nil }
        } message: {
            Text(model.chatsNotice ?? "")
        }
        .sheet(isPresented: $showSettings) {
            SettingsSheet()
        }
        .sheet(isPresented: $showSearch) {
            // Поиск, как у Claude: лист поверх шторки; выбранная сессия открывается, шторка закрывается.
            SessionSearchSheet { chat in pick(chat.id) }
        }
        .sheet(isPresented: $showPhone) {
            PhoneModelsSheet { id in
                Task { await model.selectModel(id) }
                showPhone = false
                model.activeChatID = nil
                model.screen = .chat
                onClose()
            }
            .environment(model)
        }
        .onAppear {
            let settingsScenes: [PreviewScene] = [.settings, .settingsLight, .memory, .knowledge, .computer, .modelProfile, .modelOrder, .dataPage, .modelTools]
            if let preview = model.preview, settingsScenes.contains(preview) { showSettings = true }
        }
    }

    /// Лента выбранной сессии строится до того, как шторка тронется: в тех же кадрах карточка стояла, а потом прыгала.
    private func pick(_ id: String) {
        let same = model.activeChatID == id && model.screen == .chat
        model.activeChatID = id
        model.screen = .chat
        guard !same else {
            onClose()
            return
        }
        Task {
            try? await Task.sleep(for: .milliseconds(30))
            onClose()
        }
    }

    private var noticeShown: Binding<Bool> {
        Binding(get: { model.chatsNotice != nil }, set: { if !$0 { model.chatsNotice = nil } })
    }

    private func open(_ screen: MainScreen) {
        model.screen = screen
        onClose()
    }

    @ViewBuilder
    private var chatList: some View {
        if model.listedChats.isEmpty {
            VStack(spacing: 12) {
                if model.chatsLoading {
                    ProgressView().tint(Theme.muted)
                } else if let error = model.chatsError {
                    Text(error)
                        .font(.system(size: TextSize.note))
                        .foregroundStyle(Theme.muted)
                        .multilineTextAlignment(.center)
                    Button("Повторить") {
                        Task { await model.refreshChats() }
                    }
                    .font(.system(size: TextSize.note, weight: .semibold))
                    .foregroundStyle(Theme.ink)
                    .frame(minHeight: 44)
                } else {
                    Text("Сессий пока нет")
                        .font(.system(size: TextSize.note))
                        .foregroundStyle(Theme.muted)
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 40)
            .frame(maxWidth: .infinity)
        } else {
            let pinned = model.listedChats.filter { $0.pinned }
            let recent = model.looseChats
            if !pinned.isEmpty {
                sectionTitle("Закреплённые")
                ForEach(pinned) { chat in
                    row(chat)
                }
            }
            HStack(spacing: 0) {
                sectionTitle("Недавние")
                Spacer(minLength: 0)
                Button {
                    guard !DrawerSwipe.blocksTaps else { return }
                    Haptics.tap()
                    open(.recents)
                } label: {
                    LineIcon("line.3.horizontal.decrease", size: IconSize.action)
                        .foregroundStyle(Theme.muted)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(PressScaleStyle())
                .padding(.top, 14)
                .accessibilityLabel("Все сессии")
                .accessibilityIdentifier("sidebar.all")
            }
            ForEach(recent.prefix(Self.recentLimit)) { chat in
                row(chat)
            }
        }
    }

    /// Папка раскрывается на месте; раскрытые помнятся между запусками.
    private func folderRow(_ folder: ChatFolder) -> some View {
        let open = openFolders.contains(folder.id)
        return Button {
            guard !DrawerSwipe.blocksTaps else { return }
            Haptics.tap()
            var next = openFolders
            if open { next.remove(folder.id) } else { next.insert(folder.id) }
            withAnimation(Theme.spring) { openFolders = next }
            UserDefaults.standard.set(Array(next), forKey: Self.openFoldersKey)
        } label: {
            HStack(spacing: ChatRowLabel.drawerGap) {
                Text(folder.name)
                    .font(.system(size: TextSize.body))
                    .foregroundStyle(Theme.ink)
                    .lineLimit(1)
                Spacer(minLength: 0)
                Text(String(model.chats(in: folder).count))
                    .font(.system(size: TextSize.note))
                    .foregroundStyle(Theme.subtle)
                LineIcon("chevron.right", size: IconSize.inline, weight: .semibold)
                    .foregroundStyle(Theme.subtle)
                    .rotationEffect(.degrees(open ? 90 : 0))
            }
            .padding(.leading, 12)
            .padding(.trailing, 16)
            .frame(minHeight: 48)
            .contentShape(Rectangle())
        }
        .buttonStyle(RowPressStyle())
        .contextMenu {
            Button { model.folderEdit = .rename(folder) } label: { Label("Переименовать", icon: "pencil") }
            Button(role: .destructive) { model.folderDelete = folder } label: { Label("Удалить папку", icon: "trash") }
        }
        .accessibilityIdentifier("sidebar.folder")
    }

    /// Строка раздела «Ещё»: значок, название, справа ход работы или стрелка раскрытия.
    private func moreRow(_ title: String, symbol: String, busy: Bool = false, open: Bool? = nil,
                         action: @escaping () -> Void) -> some View {
        Button {
            guard !DrawerSwipe.blocksTaps else { return }
            Haptics.tap()
            action()
        } label: {
            HStack(spacing: 16) {
                LineIcon(symbol, size: IconSize.large)
                    .foregroundStyle(Theme.ink.opacity(0.92))
                    .frame(width: 22)
                Text(title)
                    .font(.system(size: TextSize.body))
                    .foregroundStyle(Theme.ink)
                    .lineLimit(1)
                Spacer(minLength: 0)
                if busy {
                    MoonIndicator(size: 16)
                }
                if let open {
                    LineIcon("chevron.right", size: IconSize.inline, weight: .semibold)
                        .foregroundStyle(Theme.subtle)
                        .rotationEffect(.degrees(open ? 90 : 0))
                }
            }
            .padding(.leading, 12)
            .padding(.trailing, 16)
            .frame(minHeight: 48)
            .contentShape(Rectangle())
        }
        .buttonStyle(RowPressStyle())
    }

    /// Подпись раздела, как «Недавние» у Claude: 15 pt полужирным, с той же линии, что названия сессий.
    private func sectionTitle(_ text: String) -> some View {
        Text(text)
            .font(.system(size: TextSize.note, weight: .semibold))
            .foregroundStyle(Theme.muted)
            .padding(.horizontal, 12)
            .padding(.top, 24)
            .padding(.bottom, 10)
    }

    private func row(_ chat: ChatSummary) -> some View {
        let active = chat.id == model.activeChatID && model.screen == .chat
        let unread = model.unread.contains(chat.id)
        return Button {
            // Палец, ведший шторку, мог лечь на эту строку: после свайпа она не открывается.
            guard !DrawerSwipe.blocksTaps else { return }
            Haptics.tap()
            pick(chat.id)
        } label: {
            HStack(spacing: 12) {
                Text(chat.title)
                    .font(.system(size: TextSize.body))
                    .foregroundStyle(Theme.ink)
                    .lineLimit(1)
                Spacer(minLength: 0)
                if unread {
                    Circle().fill(Theme.unread).frame(width: 8, height: 8).padding(.trailing, 5)
                        .transition(.scale.combined(with: .opacity))
                } else if chat.pinned {
                    LineIcon("pin", size: IconSize.action).foregroundStyle(Theme.muted)
                }
            }
            .animation(Theme.spring, value: unread)
            .padding(.leading, 12)
            .padding(.trailing, 16)
            .frame(minHeight: 48)
            .background(active ? Theme.fillActive : Color.clear,
                        in: RoundedRectangle(cornerRadius: Radius.control, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(RowPressStyle())
        .accessibilityLabel(unread ? "\(chat.title), Новый ответ" : chat.title)
        .contextMenu {
            ChatMenuItems(chat: chat, onRename: { renaming = chat }, onDelete: { deleting = chat })
        }
    }

    private var footer: some View {
        HStack(spacing: 12) {
            Button {
                guard !DrawerSwipe.blocksTaps else { return }
                Haptics.tap()
                showSettings = true
            } label: {
                // Фото профиля 32 pt в стеклянном круге 48 pt, как у Claude.
                AvatarView(image: model.user?.avatar, name: model.user?.shownName ?? "?", size: 32)
                    .frame(width: 48, height: 48)
                    .glassChrome(Circle())
                    .contentShape(Circle())
            }
            .glassPressStyle()
            .accessibilityLabel("Настройки")

            // Поле поиска, как у Claude: открывает лист поиска.
            Button {
                guard !DrawerSwipe.blocksTaps else { return }
                Haptics.tap()
                showSearch = true
            } label: {
                Text("Поиск")
                    .font(.system(size: TextSize.body))
                    .foregroundStyle(Theme.muted)
                    .padding(.horizontal, 17)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .frame(height: 48)
                    .glassChrome(Capsule())
                    .contentShape(Capsule())
            }
            .glassPressStyle()
            .accessibilityLabel("Поиск сессий")

            Button {
                guard !DrawerSwipe.blocksTaps else { return }
                Haptics.tap()
                model.activeChatID = nil
                open(.chat)
            } label: {
                LineIcon("square.and.pencil", size: IconSize.large)
                    .foregroundStyle(Theme.buttonPrimaryText)
                    .frame(width: 48, height: 48)
                    .glassChrome(Circle(), tint: Theme.buttonPrimary)
                    .contentShape(Circle())
            }
            .glassPressStyle()
            .accessibilityLabel("Новая сессия")
        }
        .padding(.leading, 24)
        .padding(.trailing, 24)
        .padding(.top, 6)
    }
}

/// Список шторки прокручивается к началу по нажатию на часы, только пока шторка открыта: закрытая лежит под чатом,
/// и вторая такая прокрутка на экране отняла бы это у ленты (`ScrollsToTop`). Отдельный вид: смена паузы
/// пересчитывает только его, а не всю шторку.
private struct SidebarScrollsToTop: View {
    @Environment(\.motionLayer) private var layer
    @Environment(AppModel.self) private var model
    /// В «Агенте» видна его шторка, эта — за краем экрана.
    private var closed: Bool { layer.paused || model.screen == .agent }

    var body: some View {
        ScrollsToTop(enabled: !closed)
    }
}

struct RowPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(configuration.isPressed ? Theme.fill : Color.clear, in: RoundedRectangle(cornerRadius: Radius.control, style: .continuous))
    }
}
