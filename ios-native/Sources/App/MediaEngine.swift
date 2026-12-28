import AVFoundation
import Photos
import PhotosUI
import SwiftUI
import UIKit

/// Сколько загрузок вложений идёт у каждого черновика. Один признак на всё снимала первая же готовая загрузка, и вопрос
/// уходил без фото, которое ещё качалось из iCloud.
@MainActor
@Observable
final class AttachmentLoads {
    static let shared = AttachmentLoads()
    private var running: [String: Int] = [:]

    func busy(_ place: String) -> Bool { running[place] != nil }
    func begin(_ place: String) { running[place, default: 0] += 1 }

    func end(_ place: String) {
        let left = (running[place] ?? 1) - 1
        running[place] = left > 0 ? left : nil
    }
}

/// Проявка только что докачанного арта. Плитку живого ответа в его конце сменяет сохранённая: она доигрывает остаток, а не
/// встаёт резкой посреди наводки.
@MainActor
enum ArtReveal {
    static let length = 0.8
    /// Пришли с ПК, а не с диска, и ещё не показаны.
    static var fresh: Set<String> = []
    private static var started: [String: Date] = [:]

    static func begin(_ id: String) { started[id] = Date() }

    /// Сколько размытия осталось (1 — всё, 0 — картинка резкая) и сколько секунд ему идти.
    static func rest(_ id: String) -> (haze: Double, time: Double) {
        guard let start = started[id] else { return (0, 0) }
        let left = 1 - Date().timeIntervalSince(start) / length
        guard left > 0 else {
            started[id] = nil
            return (0, 0)
        }
        return (left * left, left * length)
    }
}

/// Вложения нового сообщения, картинки с сервера и действия над чатом из шторки.
extension AppModel {
    // MARK: - Вложения

    /// Фото, выбранные в галерее.
    func addPhotos(_ items: [PhotosPickerItem]) async {
        await addPictures(items) { try? await $0.loadTransferable(type: Data.self) }
    }

    /// Снимки, отмеченные в ленте последних фото меню «+» и подтверждённые кнопкой «Добавить»
    /// (просьба пользователя 18.11.2026: раньше снимок прикреплялся сразу по нажатию).
    func addLibraryPhotos(_ assets: [PHAsset]) async {
        await addPictures(assets) { await Self.photoData($0) }
    }

    private func addPictures<Source>(_ sources: [Source], load: @escaping @MainActor (Source) async -> Data?) async {
        let place = draftKey
        loading(place, true)
        defer { loading(place, false) }
        await AttachmentPrep.inOrder(sources) { source -> Result<DraftAttachment, AttachmentError> in
            guard let data = await load(source) else {
                return .failure(AttachmentError(message: "Не удалось загрузить фото из галереи."))
            }
            return await Self.prepare { try AttachmentPrep.image(data: data, name: "Фото") }
        } take: { made in
            add(made, to: place)
        }
    }

    private func loading(_ place: String, _ on: Bool) {
        if on { AttachmentLoads.shared.begin(place) } else { AttachmentLoads.shared.end(place) }
    }

    /// Байты снимка из «Фото» (с iCloud, если оригинала на телефоне нет).
    private static func photoData(_ asset: PHAsset) async -> Data? {
        let options = PHImageRequestOptions()
        options.isNetworkAccessAllowed = true
        options.deliveryMode = .highQualityFormat
        return await withCheckedContinuation { done in
            PHImageManager.default().requestImageDataAndOrientation(for: asset, options: options) { data, _, _, _ in
                done.resume(returning: data)
            }
        }
    }

    /// Снимок с камеры.
    func addCamera(_ image: UIImage) async {
        let place = draftKey
        loading(place, true)
        defer { loading(place, false) }
        add(await Self.prepare { try AttachmentPrep.image(image, name: "Снимок") }, to: place)
    }

    /// Файлы из приложения «Файлы».
    func addFiles(_ urls: [URL]) async {
        let place = draftKey
        loading(place, true)
        defer { loading(place, false) }
        let chosen = activeModelID
        var failures: [String] = []
        for url in urls {
            if let error = add(await Self.prepare { try AttachmentPrep.file(at: url, model: chosen) }, to: place) {
                failures.append(urls.count == 1 ? error : "«\(url.lastPathComponent)»: \(error)")
            }
        }
        if !failures.isEmpty { sendError = failures.joined(separator: " ") }
    }

    func removeAttachment(_ item: DraftAttachment) {
        draftAttachments.removeAll { $0.id == item.id }
    }

    /// Чтение и сжатие — вне главного потока.
    private static func prepare(_ make: @escaping @Sendable () throws -> DraftAttachment) async -> Result<DraftAttachment, AttachmentError> {
        await Task.detached(priority: .userInitiated) { () -> Result<DraftAttachment, AttachmentError> in
            do { return .success(try make()) } catch {
                return .failure(error as? AttachmentError ?? AttachmentError(message: "Не удалось добавить вложение."))
            }
        }.value
    }

    /// Готовое — в черновик той сессии, где его выбрали. Возвращает причину отказа.
    @discardableResult
    private func add(_ made: Result<DraftAttachment, AttachmentError>, to place: String) -> String? {
        switch made {
        case .success(let item):
            drafts.setAttachments(drafts.attachments(place) + [item], for: place)
            Haptics.tap()
            return nil
        case .failure(let error):
            sendError = error.message
            Haptics.error()
            return error.message
        }
    }

    /// Картинка вложения из ленты. Знакомую сессию сервер присылает ответом «без изменений», поэтому вытесненные из памяти
    /// байты берутся из самой переписки, а у ещё не принятого вопроса — из него.
    func attachmentImage(_ key: String, thumb: Bool) async -> UIImage? {
        let source = attachmentSource(key)
        return await Task.detached(priority: .userInitiated) {
            ImageStore.attachmentImage(key, thumb: thumb, source: source)
        }.value
    }

    /// Исходные байты вложения-картинки: в «Фото» уходит файл, а не то, что нарисовано на экране.
    func attachmentBytes(_ key: String) async -> Data? {
        let source = attachmentSource(key)
        return await Task.detached(priority: .userInitiated) {
            (ImageStore.data(key) ?? source.flatMap(ImageStore.decode(dataURL:))).flatMap { ImageStore.fileExtension($0) == nil ? nil : $0 }
        }.value
    }

    private func attachmentSource(_ key: String) -> String? {
        guard let id = activeChatID else { return nil }
        if let found = ChatMessage.attachment(key, in: rawChats[id]?.messages ?? []) { return found.dataURL }
        for item in [outgoing[id], delivered[id]].compactMap({ $0 }) {
            for (index, file) in item.attachments.enumerated() where ChatMessage.attachmentKey(message: item.messageID, index: index) == key {
                return file.dataURL
            }
        }
        return nil
    }

    /// Файл из отправленного вопроса — для просмотра: под своим именем, во временной папке.
    func attachmentFile(_ key: String) async -> URL? {
        guard let id = activeChatID, let found = ChatMessage.attachment(key, in: rawChats[id]?.messages ?? []) else { return nil }
        return await Task.detached(priority: .userInitiated) { () -> URL? in
            guard let bytes = ImageStore.decode(dataURL: found.dataURL) else { return nil }
            return try? SharedFiles.write(bytes, as: UUID().uuidString + "/" + found.name)
        }.value
    }

    func svgFile(_ id: String) async throws -> URL {
        guard let api else { throw URLError(.userAuthenticationRequired) }
        let data = try await api.data("/api/images/\(APIClient.pathSafe(id))/image/0")
        return try await Task.detached(priority: .userInitiated) { try SharedFiles.write(data, as: UUID().uuidString + ".svg") }.value
    }

    // MARK: - Картинки модели

    /// Картинка, которая не меняется: с диска (`SiteCache`), а если её там нет — с ПК.
    func storedPicture(_ key: String, _ load: (APIClient) async throws -> Data) async throws -> Data {
        let cache = cache, name = SiteCache.picture(key), source = api, account = user?.id
        let saved = await Task.detached(priority: .userInitiated, operation: { cache.data(name) }).value
        guard api === source, user?.id == account, !Task.isCancelled else { throw CancellationError() }
        if let saved { return saved }
        guard let source else { throw APIError.unreachable }
        let data = try await load(source)
        guard api === source, user?.id == account, !Task.isCancelled else { throw CancellationError() }
        if ImageStore.fileExtension(data) != nil { cache.put(data, as: name) }
        return data
    }

    /// Картинка, созданная моделью: `preview` — уменьшенная для ленты, иначе оригинал.
    /// Одновременные запросы одного арта (лента, сцена студии, просмотр) ждут одну загрузку.
    func artImage(_ id: String, preview small: Bool) async -> UIImage? { try? await loadArt(id, preview: small) }

    /// То же с причиной отказа: по ней видно, поможет ли повтор.
    func loadArt(_ id: String, preview small: Bool) async throws -> UIImage {
        let key = "art:\(id):" + (small ? "p" : "o")
        if let ready = ImageStore.image(key) { return ready }
        if let running = artLoads[key] { return try await running.value }
        let path = "/api/images/\(APIClient.pathSafe(id))/image/0" + (small ? "?preview=true&preview_size=960" : "")
        let load = Task { () throws -> UIImage in
            try Task.checkCancellation()
            let data: Data
            if small {
                data = try await storedPicture("art-\(id)-p") {
                    let bytes = try await $0.data(path)
                    ArtReveal.fresh.insert(id)
                    return bytes
                }
            } else if let api {
                data = try await api.data(path)
            } else {
                throw APIError.unreachable
            }
            let image = await Task.detached(priority: .userInitiated) { () -> UIImage? in
                guard let decoded = UIImage(data: data) else { return nil }
                return decoded.preparingForDisplay() ?? decoded
            }.value
            try Task.checkCancellation()
            guard let image else { throw APIError(status: 415, message: "Файл арта не читается.") }
            // «Сохранить» и «Поделиться» берут этот же файл, а не качают его заново.
            if !small { ImageStore.put(data, key: "art:\(id):file") }
            ImageStore.put(image, key: key)
            return image
        }
        artLoads[key] = load
        defer { if artLoads[key] == load { artLoads[key] = nil } }
        return try await load.value
    }

    /// Исходный файл арта, байт в байт.
    func artFile(_ id: String) async -> Data? {
        let key = "art:\(id):file"
        if let ready = ImageStore.data(key) { return ready }
        guard let api, let data = try? await api.data("/api/images/\(APIClient.pathSafe(id))/image/0"),
              self.api === api, ImageStore.fileExtension(data) != nil else { return nil }
        ImageStore.put(data, key: key)
        return data
    }

    /// Исходный файл арта для «Поделиться».
    func artFileURL(_ id: String) async -> URL? {
        guard let data = await artFile(id), let kind = ImageStore.fileExtension(data) else { return nil }
        let name = "llm-chat-" + id.replacingOccurrences(of: "[^A-Za-z0-9_-]", with: "_", options: .regularExpression)
        return await Task.detached(priority: .userInitiated) { try? SharedFiles.write(data, as: name + "." + kind) }.value
    }

    // MARK: - Видео прежних ответов

    /// Где лежит скачанный ролик: папка кэшей, система чистит её сама при нехватке места.
    private func videoURL(_ id: String) -> URL {
        let folder = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("omni", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let key = PhoneContext.sha("\(serverURL?.absoluteString ?? "")\n\(user?.id ?? 0)\n\(id)")
        return folder.appendingPathComponent("~" + key + ".mp4")
    }

    /// Скачивает ролик, если его ещё нет на телефоне, и готовит первый кадр для ленты.
    func videoFile(_ id: String) async throws -> URL {
        let target = videoURL(id)
        if FileManager.default.fileExists(atPath: target.path) { return target }
        guard let api else { throw APIError.unreachable }
        try await api.download("/api/images/nano/videos/\(APIClient.pathSafe(id))/0", to: target)
        guard self.api === api, target == videoURL(id) else { throw CancellationError() }
        _ = await videoPoster(id)
        return target
    }

    /// Первый кадр уже скачанного ролика (для плитки в ленте).
    func videoPoster(_ id: String) async -> UIImage? {
        let key = "video:\(id):poster"
        if let ready = ImageStore.image(key) { return ready }
        let file = videoURL(id)
        guard FileManager.default.fileExists(atPath: file.path) else { return nil }
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: file))
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 960, height: 960)
        guard let frame = try? await generator.image(at: .zero).image, file == videoURL(id), !Task.isCancelled else { return nil }
        let image = UIImage(cgImage: frame)
        ImageStore.put(image, key: key)
        return image
    }

    // MARK: - Действия над чатом

    func rename(_ chat: ChatSummary, to rawTitle: String) async {
        let title = rawTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty, title != chat.title else { return }
        await patch(chat, body: ["title": title]) { $0.title = title }
    }

    func setPinned(_ chat: ChatSummary, _ pinned: Bool) async {
        await patch(chat, body: ["pinned": pinned]) { $0.pinned = pinned }
        // Закреплённые сервер ставит первыми — берём его порядок.
        await refreshChats()
    }

    private func patch(_ chat: ChatSummary, body: [String: Any], change: (inout ChatSummary) -> Void) async {
        guard preview == nil, let api, let index = chats.firstIndex(where: { $0.id == chat.id }) else { return }
        // Сессия ещё не дошла до ПК — менять там нечего, название и закрепление уйдут вместе с ней.
        let onlyHere = store.chats[chat.id].map { $0.serverUpdatedAt == 0 } ?? false
        if offline, !onlyHere {
            chatsNotice = "Нет связи с ПК. Изменить эту сессию можно, когда ПК будет доступен."
            return
        }
        let previous = chats[index]
        change(&chats[index])
        keep(chats[index])
        Haptics.tap()
        if onlyHere { return }
        do {
            _ = try await api.json("/api/chats/\(APIClient.pathSafe(chat.id))/metadata", method: "PATCH", body: body)
            guard self.api === api else { return }
            meetServer(chat.id, title: body["title"] as? String, model: nil)
        } catch {
            guard self.api === api else { return }
            if let position = chats.firstIndex(where: { $0.id == chat.id }) { chats[position] = previous }
            keep(previous)
            chatsNotice = (error as? APIError)?.message ?? "Не удалось изменить сессию."
            Haptics.error()
        }
    }

    /// Название и закрепление — и в копии сессии на телефоне.
    private func keep(_ summary: ChatSummary) {
        rawChats[summary.id]?.title = summary.title
        store.settle(summary.id) { local in
            local.title = summary.title
            local.pinned = summary.pinned
        }
    }

    /// Сессия есть только на этом телефоне: до ПК не дошла ни она, ни её первый вопрос. Корзины для неё нет.
    func onlyHere(_ id: String) -> Bool {
        if let local = store.chats[id] { return local.serverUpdatedAt == 0 }
        return queued[id]?.isEmpty == false && rawChats[id] == nil && serverChats?.contains(id) == false
    }

    /// Удаление: сервер кладёт чат в корзину, вернуть его можно сразу (`offerUndo`) или оттуда.
    func delete(_ chat: ChatSummary) async {
        guard preview == nil, let api else { return }
        // Чат только на телефоне: на ПК удалять нечего. Не ушедший вопрос всё же мог и дойти — со связью это видно там.
        if onlyHere(chat.id), offline || store.chats[chat.id] != nil {
            dropPhoneSession(chat.id)
            chats.removeAll { $0.id == chat.id }
            lives[chat.id] = nil
            liveRaw[chat.id] = nil
            threadCache[chat.id] = nil
            if activeChatID == chat.id { activeChatID = nil }
            Haptics.success()
            return
        }
        if offline {
            chatsNotice = "Нет связи с ПК. Удалить эту сессию можно, когда ПК будет доступен."
            Haptics.error()
            return
        }
        do {
            var trashed = true
            do {
                _ = try await api.json("/api/chats/\(APIClient.pathSafe(chat.id))", method: "DELETE")
            } catch let error as APIError where error.status == 404 {
                // На ПК её уже удалили или там её и не было — осталось убрать здесь.
                trashed = false
            }
            dropPhoneSession(chat.id)
            chats.removeAll { $0.id == chat.id }
            lives[chat.id] = nil
            liveRaw[chat.id] = nil
            threadCache[chat.id] = nil
            if activeChatID == chat.id { activeChatID = nil }
            if trashed { offerUndo(chat) }
            Haptics.success()
        } catch {
            chatsNotice = (error as? APIError)?.message ?? "Не удалось удалить сессию."
            Haptics.error()
        }
    }
}
