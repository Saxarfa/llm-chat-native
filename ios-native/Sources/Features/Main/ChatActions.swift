import SwiftUI
import UIKit

/// Переименование и удаление чата: одинаковые окна в шторке, на экране «Недавние» и в «⋯» шапки чата.
struct ChatActions: ViewModifier {
    @Environment(AppModel.self) private var model
    @Binding var renaming: ChatSummary?
    @Binding var deleting: ChatSummary?
    @State private var newTitle = ""

    func body(content: Content) -> some View {
        content
            .onChange(of: renaming?.id) { _, _ in
                if let chat = renaming { newTitle = chat.title }
            }
            .alert("Название сессии", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
                TextField("Название", text: $newTitle)
                Button("Сохранить") {
                    if let chat = renaming {
                        let title = newTitle
                        Task { await model.rename(chat, to: title) }
                    }
                    renaming = nil
                }
                Button("Отмена", role: .cancel) { renaming = nil }
            }
            .confirmationDialog("Удалить сессию?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                                titleVisibility: .visible) {
                Button("Удалить", role: .destructive) {
                    if let chat = deleting {
                        Task { await model.delete(chat) }
                    }
                    deleting = nil
                }
                Button("Отмена", role: .cancel) { deleting = nil }
            } message: {
                let title = deleting?.title ?? ""
                Text(deleting.map { model.onlyHere($0.id) } == true
                     ? "«\(title)» есть только на этом телефоне и удалится насовсем."
                     : "«\(title)» переместится в корзину.")
            }
    }
}

extension View {
    func chatActions(renaming: Binding<ChatSummary?>, deleting: Binding<ChatSummary?>) -> some View {
        modifier(ChatActions(renaming: renaming, deleting: deleting))
    }
}

/// Пункты меню сессии, как у Claude: «Закрепить», затем «Поделиться» и «Переименовать», внизу красная
/// «Удалить». «Поделиться» отдаёт переписку текстом (ссылок на сессии у сайта нет);
/// «Добавить в проект» не показывается: проектов у сайта нет.
struct ChatMenuItems: View {
    @Environment(AppModel.self) private var model
    let chat: ChatSummary
    let onRename: () -> Void
    let onDelete: () -> Void

    var body: some View {
        Button {
            Task { await model.setPinned(chat, !chat.pinned) }
        } label: {
            Label(chat.pinned ? "Открепить" : "Закрепить", icon: chat.pinned ? "pin.slash" : "pin")
        }
        FolderMenu(chat: chat)
        Divider()
        Button {
            Task { await ChatShare.share(chat, model: model) }
        } label: {
            Label("Поделиться", icon: "square.and.arrow.up")
        }
        Button(action: onRename) {
            Label("Переименовать", icon: "pencil")
        }
        Button {
            Haptics.tap()
            Task { await model.generateTitle(chat) }
        } label: {
            Label("Придумать название", icon: "sparkles")
        }
        Divider()
        Button(role: .destructive, action: onDelete) {
            Label("Удалить", icon: "trash")
        }
    }
}

/// «Поделиться» сессией: вся переписка Markdown-текстом через системное меню «Поделиться».
enum ChatShare {
    @MainActor
    static func share(_ chat: ChatSummary, model: AppModel) async {
        guard let text = await model.transcript(of: chat) else { return }
        Haptics.tap()
        present(text)
    }

    @MainActor
    static func present(_ text: String) {
        present(items: [text])
    }

    /// Системное окно «Поделиться» поверх самого верхнего экрана (меню и шторки тоже экраны).
    @MainActor
    static func present(items: [Any]) {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        guard let window = scenes.flatMap(\.windows).first(where: \.isKeyWindow) ?? scenes.first?.windows.first,
              var top = window.rootViewController else { return }
        while let next = top.presentedViewController, !next.isBeingDismissed {
            if next is UIActivityViewController { return }
            top = next
        }
        let sheet = UIActivityViewController(activityItems: items, applicationActivities: nil)
        sheet.popoverPresentationController?.sourceView = top.view
        top.present(sheet, animated: true)
    }
}

extension AppModel {
    /// Переписка сессии текстом: из открытой ленты, кэша, с сервера или из копии на телефоне.
    func transcript(of chat: ChatSummary) async -> String? {
        var messages: [FeedMessage] = threadChatID == chat.id && !thread.isEmpty ? thread : (threadCache[chat.id] ?? [])
        if messages.isEmpty, preview == nil, !offline, !onlyHere(chat.id), let api,
           let status = try? await api.json("/api/chat/status/\(APIClient.pathSafe(chat.id))"),
           let raw = (status["chat"] as? [String: Any])?["messages"] as? [[String: Any]] {
            messages = await Task.detached(priority: .userInitiated) {
                FeedMessage.build(from: raw.map { ChatMessage(json: $0) })
            }.value
        }
        if messages.isEmpty, let saved = store.chats[chat.id]?.messages {
            messages = await Task.detached(priority: .userInitiated) {
                FeedMessage.build(from: saved.map { ChatMessage(json: $0) })
            }.value
        }
        guard !messages.isEmpty else {
            chatsNotice = "Не удалось получить переписку этой сессии."
            return nil
        }
        var parts = ["# \(chat.title)"]
        for message in messages {
            let who = message.isUser
                ? (user?.shownName ?? "Вы")
                : (message.model.isEmpty ? "Модель" : settings.modelName(message.model))
            var body = message.text
            let files = message.attachments.map { "Вложение: \($0.name)" }
            if !files.isEmpty { body += (body.isEmpty ? "" : "\n\n") + files.joined(separator: "\n") }
            parts.append("**\(who):**\n\n\(body)")
        }
        return parts.joined(separator: "\n\n")
    }
}

/// Сколько времени назад менялся чат: «2 минуты назад», «вчера», «3 недели назад».
enum RelativeTime {
    private static let formatter: RelativeDateTimeFormatter = {
        let formatter = RelativeDateTimeFormatter()
        formatter.locale = Locale(identifier: "ru_RU")
        formatter.unitsStyle = .full
        formatter.dateTimeStyle = .named
        return formatter
    }()

    /// `millis` — время сервера в миллисекундах.
    static func text(_ millis: Double, now: Date = Date()) -> String {
        guard millis > 0 else { return "" }
        let date = Date(timeIntervalSince1970: millis / 1000)
        if now.timeIntervalSince(date) < 60 { return "только что" }
        return formatter.localizedString(for: date, relativeTo: now)
    }
}

/// Фото профиля (с сайта приходит как `data:image/...;base64,...`) или первая буква имени.
struct AvatarView: View {
    let image: String?
    let name: String
    var size: CGFloat = 40
    @State private var loaded: Loaded?

    private struct Loaded {
        let key: String
        let picture: UIImage?
    }

    var body: some View {
        let key = AvatarCache.key(image, side: size)
        let own = loaded.flatMap { $0.key == key ? $0 : nil }
        Group {
            if let picture = own?.picture ?? AvatarCache.ready(key) {
                Image(uiImage: picture)
                    .resizable()
                    .scaledToFill()
            } else if key != nil, own == nil {
                // Фото ещё раскодируется.
                Theme.fillActive
            } else {
                Text(String(name.prefix(1)).uppercased())
                    .font(.system(size: size * 0.42, weight: .semibold))
                    .foregroundStyle(Theme.ink)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Theme.fillActive)
            }
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
        .accessibilityHidden(true)
        .task(id: key) {
            guard let key, let image else { return }
            loaded = Loaded(key: key, picture: await AvatarCache.load(image, key: key, side: size))
        }
    }
}

/// Раскодированные аватары: одна и та же строка не разбирается заново при каждой отрисовке.
enum AvatarCache {
    private static let cache = NSCache<NSString, UIImage>()

    static func image(_ source: String?) -> UIImage? {
        guard let source, let key = key(source, side: 0) else { return nil }
        if let cached = ready(key) { return cached }
        guard let data = data(source), let image = UIImage(data: data) else { return nil }
        cache.setObject(image, forKey: key as NSString)
        return image
    }

    /// Ключ кружка размера `side`; `nil` — фото нет. Длина в байтах: счёт знаков обходил бы сотни килобайт на каждой отрисовке.
    static func key(_ source: String?, side: CGFloat) -> String? {
        guard let source, source.hasPrefix("data:") else { return nil }
        return "\(source.suffix(64))\(source.utf8.count)@\(Int(side))"
    }

    static func ready(_ key: String?) -> UIImage? {
        key.flatMap { cache.object(forKey: $0 as NSString) }
    }

    /// Копия под размер кружка, вне главного потока: обложка актёра приходит до 960 px. Запас — для неквадратных.
    static func load(_ source: String, key: String, side: CGFloat) async -> UIImage? {
        if let ready = ready(key) { return ready }
        return await Task.detached(priority: .userInitiated) {
            guard let data = data(source), let image = ImageStore.downsample(data, maxPixel: side * 4) else { return nil }
            cache.setObject(image, forKey: key as NSString)
            return image
        }.value
    }

    private static func data(_ source: String) -> Data? {
        guard let comma = source.firstIndex(of: ",") else { return nil }
        return Data(base64Encoded: String(source[source.index(after: comma)...]), options: .ignoreUnknownCharacters)
    }

    /// Есть ли прозрачные точки. Одного канала прозрачности мало: он бывает и у сплошного снимка, а PNG в разы тяжелее.
    private static func transparent(_ image: UIImage) -> Bool {
        guard let picture = image.cgImage else { return false }
        let side = 256
        var alpha = [UInt8](repeating: 255, count: side * side)
        return alpha.withUnsafeMutableBytes { bytes in
            guard let context = CGContext(data: bytes.baseAddress, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side,
                                          space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.alphaOnly.rawValue) else { return false }
            let area = CGRect(x: 0, y: 0, width: side, height: side)
            context.clear(area)
            context.draw(picture, in: area)
            return bytes.contains { $0 < 250 }
        }
    }

    /// Квадрат 256×256 из середины снимка, как `avatarFile` на сайте; JPEG, чтобы строка была короткой, а прозрачное — PNG.
    static func encode(_ image: UIImage) -> String? {
        let side = min(image.size.width, image.size.height)
        guard side > 0 else { return nil }
        // Без масштаба экрана: с ним выходило 768×768.
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: 256, height: 256), format: format)
        let square = renderer.image { _ in
            let scale = 256 / side
            let width = image.size.width * scale, height = image.size.height * scale
            image.draw(in: CGRect(x: (256 - width) / 2, y: (256 - height) / 2, width: width, height: height))
        }
        if transparent(square), let data = square.pngData() {
            return "data:image/png;base64," + data.base64EncodedString()
        }
        guard let data = square.jpegData(compressionQuality: 0.85) else { return nil }
        return "data:image/jpeg;base64," + data.base64EncodedString()
    }
}

/// Строка чата со значком: в шторке — одна строка, на экране «Недавние» — со временем.
/// Размеры — по снимкам Claude 16.11.2026: название 17 pt, время 15 pt, значок ~19 pt в рамке 26.
struct ChatRowLabel: View {
    static let iconSize = IconSize.row
    static let iconFrame: CGFloat = 26
    /// Рамка значка → текст: в шторке текст начинается в 60,5 pt от края экрана.
    static let drawerGap: CGFloat = 11.5

    let chat: ChatSummary
    var showTime = false
    /// Ответ пришёл, пока сессию не открывали: синяя точка справа, как у Claude.
    var unread = false
    var gap: CGFloat = ChatRowLabel.drawerGap

    var body: some View {
        HStack(alignment: showTime ? .top : .center, spacing: gap) {
            LineIcon(chat.pinned ? "pin" : "message", size: Self.iconSize)
                .foregroundStyle(Theme.ink.opacity(0.88))
                .frame(width: Self.iconFrame)
                .padding(.top, showTime ? 2 : 0)
            VStack(alignment: .leading, spacing: 5) {
                Text(chat.title)
                    .font(.system(size: TextSize.body))
                    .foregroundStyle(Theme.ink)
                    .lineLimit(1)
                if showTime {
                    let time = RelativeTime.text(chat.updatedAt)
                    if !time.isEmpty {
                        Text(time)
                            .font(.system(size: TextSize.note))
                            .foregroundStyle(Theme.subtle)
                    }
                }
            }
            Spacer(minLength: 0)
            if unread {
                Circle()
                    .fill(Theme.unread)
                    .frame(width: 8, height: 8)
                    .padding(.top, showTime ? 8 : 0)
                    .transition(.scale.combined(with: .opacity))
                    .accessibilityLabel("Новый ответ")
            }
        }
        .animation(Theme.spring, value: unread)
    }
}
